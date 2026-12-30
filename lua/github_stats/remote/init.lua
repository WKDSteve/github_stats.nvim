---@module 'github_stats.remote'
---@brief Where the history lives: a data repository GitHub Actions fills ("remote", the default) or this machine's own folder ("local").
---@description
--- Remote mode: a private GitHub repository holds `config.json` and `data/`. A scheduled workflow in it
--- (`templates/vault/.github/workflows/collect.yml`) runs `scripts/github_stats.lua collect` once a day and commits
--- the result. Every machine only clones and pulls it: the same history everywhere, nothing fetched twice, no commits
--- of stats in an editor config, and no 14-day window lost on a day without an editor.
---
--- Local mode is the plugin as it was: this Neovim fetches into its own folder (`config_dir`/`data_dir`).
---
--- How the mode is decided, first match wins:
---   1. `setup({ storage = "local" | "remote" | { mode = ... } })`
---   2. `setup({ config_dir = ... })` or `data_dir`: the user manages the folder, so "local"
---   3. the answer of the setup guide on this machine (the state file, `M.state_file()`)
---   4. "remote"
--- The repository and the clone folder come from `storage.repo`/`storage.dir`, else from the state file. Remote mode
--- without a known repository is "unset": the plugin keeps fetching locally until the guide (`:GithubStats setup`)
--- has run, so nothing is lost while the user decides.

local M = {}

local proc = require("github_stats.remote.proc")

M.WORKFLOW_FILE = "collect.yml"
M.SECRET_NAME = "GH_STATS_TOKEN"
M.DEFAULT_REPO_NAME = "github-stats-vault"
M.PLUGIN_URL = "https://github.com/WKDSteve/github_stats.nvim.git"
M.LIB_URL = "https://github.com/WKDSteve/lib.nvim.git"
---The tag a data repository's workflow clones github_stats.nvim and lib.nvim at: immutable, set on both repositories,
---not a release. A new one is cut only when the collect path changes (docs/FEATURES/REMOTE.md, "Pinned code"); the
---setup guide offers to move an older workflow to it.
M.COLLECT_REF = "collect-2026.11.14"
---The file `remote.create` keeps in the `.git` of a new data repository until it is on GitHub. It stays when Neovim
---quits or is killed in between.
M.CREATING_MARKER = "github_stats-creating"

---@type GHStats.Storage|nil
local current = nil

---@return string
function M.state_file()
  return vim.fn.stdpath("data") .. "/github_stats.nvim-remote.json"
end

---@return string
function M.default_dir()
  return vim.fn.stdpath("data") .. "/github_stats.nvim-vault"
end

---The state file as it is now.
---@return GHStats.StorageState state empty when there is none, or none that can be used
---@return string|nil broken the bytes of a file that is no state
---@return string|nil err why a file that is there could not be read
local function load_state()
  local path = M.state_file()
  local text, err = require("lib.nvim.fs.read")(path)
  if not text then
    local _, _, code = (vim.uv or vim.loop).fs_lstat(path)
    if code == "ENOENT" or code == "ENOTDIR" then
      return {}
    end
    return {}, nil, tostring(err)
  end
  if text == "" then
    return {}
  end
  local doc = require("lib.nvim.json").decode((require("lib.lua.strings.core").strip_bom(text)))
  if type(doc) ~= "table" or require("lib.lua.null").is_null(doc) or doc[1] ~= nil then
    return {}, text
  end
  return doc
end

---@return GHStats.StorageState
function M.read_state()
  return (load_state())
end

---Merge `patch` into the state file (a `false` value removes a key). A broken file is copied beside itself first
---(`lib.nvim.fs.quarantine`); one that cannot be read or copied is not written over.
---@param patch GHStats.StorageState|table
---@return boolean ok
---@return string|nil err
---@return string|nil backup the file that holds the bytes of a broken one
function M.write_state(patch)
  local state, broken, read_err = load_state()
  if read_err then
    return false, ("%s cannot be read and is left as it is: %s"):format(M.state_file(), read_err)
  end
  local backup
  if broken then
    local found, quarantine = pcall(require, "lib.nvim.fs.quarantine")
    if not found then
      return false, M.state_file() .. " is broken, and lib.nvim.fs.quarantine is missing, update lib.nvim"
    end
    local kept, kept_err
    backup, kept, kept_err = quarantine(M.state_file(), broken)
    if not kept then
      return false, ("%s is broken and could not be copied: %s"):format(M.state_file(), tostring(kept_err))
    end
  end
  for key, value in pairs(patch) do
    if value == false and key ~= "deferred" then
      state[key] = nil
    else
      state[key] = value
    end
  end
  vim.fn.mkdir(vim.fs.dirname(M.state_file()), "p")
  local ok, err = require("lib.nvim.fs.json").write(M.state_file(), state)
  return ok, err, backup
end

---@param repo any
---@return boolean
function M.valid_repo(repo)
  return type(repo) == "string" and repo:match("^[%w._-]+/[%w._-]+$") ~= nil
end

---Decide the storage from the `setup()` options and the state file (see the module header).
---@param opts table|nil the options given to `setup()`
---@param state GHStats.StorageState|nil defaults to the state file
---@return GHStats.Storage storage
---@return string|nil err a value in `opts.storage` that was ignored
function M.resolve(opts, state)
  opts = opts or {}
  state = state or M.read_state()
  local raw = opts.storage
  local err

  ---@type GHStats.StorageOptions
  local given = {}
  if type(raw) == "string" then
    given.mode = raw
  elseif type(raw) == "table" then
    given = raw
  elseif raw ~= nil then
    err = ("storage must be a string or a table, got %s"):format(type(raw))
  end

  -- A copy: the caller's table is not ours to change.
  given = vim.deepcopy(given)
  if given.mode ~= nil and given.mode ~= "remote" and given.mode ~= "local" then
    err = ("storage.mode must be 'remote' or 'local', got %s"):format(vim.inspect(given.mode))
    given.mode = nil
  end
  if given.repo ~= nil and not M.valid_repo(given.repo) then
    err = ("storage.repo must look like owner/name, got %s"):format(vim.inspect(given.repo))
    given.repo = nil
  end

  local custom_paths = opts.config_dir ~= nil or opts.data_dir ~= nil
  local mode = given.mode
    or (custom_paths and "local")
    or ((state.mode == "local" or state.mode == "remote") and state.mode)
    or "remote"

  -- Only a folder from the options was typed: "~" and "$VAR" in it are resolved, once. The state file holds the
  -- resolved folder, and a "$NAME" in that or in the default is part of the name.
  local dir = given.dir and vim.fn.expand(given.dir) or state.dir or M.default_dir()
  local interval = tonumber(given.pull_interval_minutes) or 60
  if interval < 1 then
    interval = 60
  end
  interval = math.floor(interval)

  -- The sync on start: nil follows the pull interval, true is every start, false never, a number of minutes is the
  -- least age of the last sync before a start pulls again.
  local on_start = given.sync_on_start
  ---@type integer|false
  local start_minutes = interval
  if on_start == true then
    start_minutes = 0
  elseif on_start == false then
    start_minutes = false
  elseif type(on_start) == "number" and on_start >= 0 then
    start_minutes = math.floor(on_start)
  elseif on_start ~= nil then
    err = ("storage.sync_on_start must be true, false or minutes >= 0, got %s"):format(vim.inspect(on_start))
  end

  return {
    mode = mode,
    repo = given.repo or (M.valid_repo(state.repo) and state.repo or nil),
    dir = vim.fs.normalize(dir, { expand_env = false }),
    pull_interval_minutes = interval,
    sync_on_start = start_minutes,
    explicit_mode = given.mode ~= nil,
    deferred = state.deferred == true,
  },
    err
end

---Whether `dir` holds a data repository whose creation did not finish (or runs right now, in another Neovim). Only
---the marker says so: a repository without an `origin` is not taken for one, that can be wanted.
---@param dir string
---@return boolean
function M.unfinished(dir)
  return (vim.uv or vim.loop).fs_lstat(dir .. "/.git/" .. M.CREATING_MARKER) ~= nil
end

---@param s GHStats.Storage
---@return GHStats.StorageStatus
function M.status(s)
  if s.mode == "local" then
    return "local"
  end
  if vim.fn.isdirectory(s.dir .. "/.git") == 1 then
    return M.unfinished(s.dir) and "interrupted" or "ready"
  end
  if s.repo then
    return "clone"
  end
  return "unset"
end

---@param s GHStats.Storage|nil
---@return nil
function M.set_current(s)
  current = s
end

---@return GHStats.Storage|nil
function M.current()
  return current
end

---Whether this session reads its history from the data repository (and must not fetch itself).
---@return boolean
function M.active()
  return current ~= nil and M.status(current) == "ready"
end

-- -----------------------------------------------------------------------------------------------
-- git on the clone
-- -----------------------------------------------------------------------------------------------

---Clone the data repository into `s.dir` (through `gh` when it is there: it brings the credentials).
---@param s GHStats.Storage
---@param on_done fun(ok: boolean, err: string|nil)
---@return nil
function M.clone(s, on_done)
  if not s.repo then
    on_done(false, "no data repository known")
    return
  end
  vim.fn.mkdir(vim.fs.dirname(s.dir), "p")
  local cmd
  if require("github_stats.installed")("gh") then
    cmd = { "gh", "repo", "clone", s.repo, s.dir, "--", "--quiet" }
  else
    cmd = { "git", "clone", "--quiet", ("https://github.com/%s.git"):format(s.repo), s.dir }
  end
  proc.exec(cmd, { timeout_ms = 300000 }, function(res)
    on_done(res.ok, res.ok and nil or proc.reason(res))
  end)
end

---The git client of the clone: `lib.nvim.git` (its network verbs never wait for a password prompt). Specs replace it.
M.git = require("lib.nvim.git")

---What `git pull --ff-only` says when files it would check out already lie in the tree, untracked.
M.UNTRACKED_BLOCK = "untracked working tree files would be overwritten"

---@param out string|nil git output separated by NUL bytes
---@return string[]
local function split_z(out)
  local items = {}
  for item in (out or ""):gmatch("([^%z]+)") do
    items[#items + 1] = item
  end
  return items
end

---The untracked files that also exist in the upstream's tree: the ones a fast-forward would have to overwrite.
---@param untracked_z string output of `ls-files --others --exclude-standard -z`
---@param tree_z string output of `ls-tree -r -z --full-tree @{upstream}`
---@return string[] paths in the order git listed them as untracked
---@return table<string, string> blobs path -> the upstream's blob id
function M.blocking_paths(untracked_z, tree_z)
  local blobs = {}
  for entry in (tree_z or ""):gmatch("([^%z]+)") do
    local kind, id, path = entry:match("^%d+ (%a+) (%x+)\t(.+)$")
    if kind == "blob" then
      blobs[path] = id
    end
  end
  local paths = {}
  for _, path in ipairs(split_z(untracked_z)) do
    if blobs[path] then
      paths[#paths + 1] = path
    end
  end
  return paths, blobs
end

---@alias GHStats.GitRunner fun(args: string[], input: string|nil, on_done: fun(res: Lib.Git.RunResult))

---Sort the untracked files in the way of the upstream into those byte-identical with it (left by an interrupted
---checkout of the very same commit) and those that differ. Only reads; `run` decides sync or async.
---@param run GHStats.GitRunner
---@param on_done fun(stray: { identical: string[], differing: string[] }|nil, err: string|nil)
---@return nil
local function classify_stray(run, on_done)
  run({ "ls-files", "--others", "--exclude-standard", "-z" }, nil, function(ls)
    if not ls.ok then
      return on_done(nil, proc.reason(ls))
    end
    run({ "ls-tree", "-r", "-z", "--full-tree", "@{upstream}" }, nil, function(tree)
      if not tree.ok then
        return on_done(nil, proc.reason(tree))
      end
      local paths, blobs = M.blocking_paths(ls.stdout or "", tree.stdout or "")
      if #paths == 0 then
        return on_done({ identical = {}, differing = {} })
      end
      -- hash-object runs the same filters a checkout would (line endings), so an untouched checkout hashes equal.
      run({ "hash-object", "--stdin-paths" }, table.concat(paths, "\n") .. "\n", function(hashed)
        if not hashed.ok then
          return on_done(nil, proc.reason(hashed))
        end
        local ids = vim.split(vim.trim(hashed.stdout or ""), "%s+", { trimempty = true })
        local stray = { identical = {}, differing = {} }
        for i, path in ipairs(paths) do
          local bucket = ids[i] == blobs[path] and stray.identical or stray.differing
          bucket[#bucket + 1] = path
        end
        on_done(stray)
      end)
    end)
  end)
end

---@param s GHStats.Storage
---@param async boolean
---@return GHStats.GitRunner
local function runner(s, async)
  return function(args, input, on_done)
    local opts = { dir = s.dir, timeout_ms = 60000, read_only = true, input = input }
    if async then
      M.git.run_async(args, opts, on_done)
    else
      on_done(M.git.run(args, opts))
    end
  end
end

---The untracked files in the clone that stand in the way of a fast-forward to the upstream, sorted into those
---identical with it and those that differ. Blocks (`:checkhealth`).
---@param s GHStats.Storage
---@return { identical: string[], differing: string[] }|nil stray
---@return string|nil err
function M.stray_files(s)
  local result, failure
  classify_stray(runner(s, false), function(stray, err)
    result, failure = stray, err
  end)
  return result, failure
end

---The index lock a killed git leaves behind, nil when there is none.
---@param s GHStats.Storage
---@return string|nil path
function M.index_lock(s)
  local path = s.dir .. "/.git/index.lock"
  return vim.uv.fs_stat(path) and path or nil
end

---A private copy of the clone that a packaged Windows app (the Claude desktop app) keeps for the processes it
---starts: new files they write below `%LOCALAPPDATA%` land in `%LOCALAPPDATA%\Packages\<app>\LocalCache\Local\...`
---instead, and they see that copy laid over the real folder. Such a process sees the copy's old `.git` together with
---the real clone's newer files, which then look untracked. Nil when there is none (always off Windows).
---@param s GHStats.Storage
---@return string|nil copy the shadowing clone's folder
function M.shadow(s)
  local base = vim.env.LOCALAPPDATA
  if not base or base == "" then
    return nil
  end
  base = vim.fs.normalize(base)
  local dir = vim.fs.normalize(s.dir)
  local prefix = base:lower() .. "/"
  if dir:lower():sub(1, #prefix) ~= prefix then
    return nil
  end
  local rel = dir:sub(#prefix + 1)
  for _, pkg in ipairs(vim.fn.glob(base .. "/Packages/*", false, true)) do
    local copy = vim.fs.normalize(pkg) .. "/LocalCache/Local/" .. rel
    if vim.uv.fs_stat(copy .. "/.git") then
      return copy
    end
  end
  return nil
end

---@param s GHStats.Storage
---@param copy string
---@return string
local function shadow_reason(s, copy)
  return (
    "%s is overlaid by an app's private copy (%s): this process sees that copy's old git state, so it does not "
    .. "pull; move the copy away (it holds nothing the data repository lacks once its commits are pushed)"
  ):format(s.dir, copy)
end

---@param paths string[]
---@return string
local function some(paths)
  local shown = vim.list_slice(paths, 1, 3)
  return table.concat(shown, ", ") .. (#paths > #shown and (", ... (%d more)"):format(#paths - #shown) or "")
end

---Pull the data repository (fast-forward only: the workflow is the only writer of `data/`).
---
---A pull killed while it checks out (its timeout, Neovim closing) leaves part of the new commit's files in the tree,
---untracked, with HEAD still on the old commit; every later pull then stops at "untracked working tree files would be
---overwritten". When every such file is byte-identical with the upstream's, they are removed and the pull runs once
---more; if any differs, nothing is removed and the error names them. A stale `index.lock` is only reported.
---@param s GHStats.Storage
---@param on_done fun(ok: boolean, err: string|nil, changed: boolean)
---@return nil
function M.pull(s, on_done)
  local function pull(retry)
    M.git.pull_async({ dir = s.dir }, function(ok, err, changed)
      if not ok and retry and tostring(err):find(M.UNTRACKED_BLOCK, 1, true) then
        return retry(err)
      end
      if not ok and tostring(err):find("index.lock", 1, true) and M.index_lock(s) then
        err = ("%s\n(if no git runs in %s, the lock was left by a killed git: remove %s by hand)"):format(
          err,
          s.dir,
          M.index_lock(s)
        )
      end
      -- `changed` is nil when git could not say (no HEAD before the pull): then the read memo is dropped anyway.
      on_done(ok, err, ok and changed ~= false)
    end)
  end
  pull(function(pull_err)
    -- Under an app's private copy the "untracked" files are the real clone's own: removing them would damage it.
    local copy = M.shadow(s)
    if copy then
      return on_done(false, ("%s\n(%s)"):format(pull_err, shadow_reason(s, copy)), false)
    end
    classify_stray(runner(s, true), function(stray, err)
      if not stray then
        return on_done(false, ("%s\n(could not compare the untracked files with origin: %s)"):format(pull_err, err), false)
      end
      if #stray.differing == 0 and #stray.identical == 0 then
        return on_done(false, pull_err, false)
      end
      if #stray.differing > 0 then
        return on_done(
          false,
          ("%s\n%d untracked file(s) in %s differ from origin, nothing removed: %s"):format(
            pull_err,
            #stray.differing,
            s.dir,
            some(stray.differing)
          ),
          false
        )
      end
      for _, path in ipairs(stray.identical) do
        local removed, why = os.remove(s.dir .. "/" .. path)
        if not removed then
          return on_done(false, ("%s\n(could not remove %s: %s)"):format(pull_err, path, tostring(why)), false)
        end
      end
      require("github_stats.config").notify(
        ("[github-stats] Removed %d untracked file(s) in %s identical with origin (left by an interrupted pull)"):format(
          #stray.identical,
          s.dir
        ),
        "info"
      )
      pull(nil)
    end)
  end)
end

---What the reflog of the clone calls a rebase that `commit_and_push` started (`GIT_REFLOG_ACTION`).
local REFLOG_ACTION = "github_stats.nvim sync"

---Commit `path` when it changed, rebase onto what the workflow pushed in the meantime, push. Nothing to commit is a
---success with `pushed = false`.
---@param s GHStats.Storage
---@param path string relative to the clone
---@param message string
---@param on_done fun(ok: boolean, err: string|nil, pushed: boolean)
---@return nil
local function commit_and_push(s, path, message, on_done)
  local git = M.git
  local opts = { dir = s.dir, timeout_ms = 120000, env = { GIT_TERMINAL_PROMPT = "0" } }
  local function failed(res)
    on_done(false, proc.reason(res), false)
  end
  -- A rebase left half way (by an earlier version, or by hand) is the user's to finish: a commit now would go into it,
  -- and the abort below would throw it away together with what was repaired so far.
  for _, name in ipairs({ "rebase-merge", "rebase-apply" }) do
    if vim.fn.isdirectory(s.dir .. "/.git/" .. name) == 1 then
      local hint = "a rebase in %s is not finished: git rebase --continue, or --abort, there"
      return on_done(false, hint:format(s.dir), false)
    end
  end
  local function rebase_and_push()
    local pull_opts = vim.deepcopy(opts)
    pull_opts.env.GIT_REFLOG_ACTION = REFLOG_ACTION
    git.run_async({ "pull", "--rebase", "--quiet" }, pull_opts, function(rebase)
      if not rebase.ok then
        -- A conflict stops the rebase half way: detached, with conflict markers in config.json, which the plugin then
        -- cannot read. Back to the own commit; without a rebase in progress this only says so. Only a rebase of our
        -- own, though: the pull fails as well when the user started one since the check above, and that one stays.
        local last_action = { "log", "--walk-reflogs", "-1", "--no-show-signature", "--format=%gs", "HEAD" }
        git.run_async(last_action, opts, function(last)
          if not last.ok or not vim.startswith(last.stdout or "", REFLOG_ACTION) then
            return failed(rebase)
          end
          git.run_async({ "rebase", "--abort" }, opts, function()
            failed(rebase)
          end)
        end)
        return
      end
      git.push_async({ dir = s.dir }, function(ok, err)
        on_done(ok, err, ok)
      end)
    end)
  end
  git.run_async({ "status", "--porcelain", "--", path }, opts, function(st)
    if not st.ok then
      return failed(st)
    end
    if vim.trim(st.stdout or "") == "" then
      -- Committed by an earlier sync that could not push (no network): without this the commit stayed local for
      -- good, and every fast-forward pull refused as soon as the workflow had pushed its next day.
      git.run_async({ "rev-list", "--count", "@{upstream}..HEAD", "--", path }, opts, function(ahead)
        if ahead.ok and (tonumber(vim.trim(ahead.stdout or "")) or 0) > 0 then
          return rebase_and_push()
        end
        on_done(true, nil, false)
      end)
      return
    end
    git.run_async({ "add", "--", path }, opts, function(add)
      if not add.ok then
        return failed(add)
      end
      git.run_async({ "commit", "--quiet", "-m", message, "--", path }, opts, function(commit)
        if not commit.ok then
          return failed(commit)
        end
        rebase_and_push()
      end)
    end)
  end)
end

---Commit and push a changed `config.json` (the one file a machine writes), after a rebase onto what the workflow
---pushed in the meantime. Nothing to do is a success.
---@param s GHStats.Storage
---@param on_done fun(ok: boolean, err: string|nil, pushed: boolean)
---@return nil
function M.push_config(s, on_done)
  commit_and_push(s, "config.json", "config: tracked repositories changed", on_done)
end

---Where the workflow lives in a clone.
---@param s GHStats.Storage
---@return string
function M.workflow_path(s)
  return s.dir .. "/.github/workflows/" .. M.WORKFLOW_FILE
end

---The github_stats.nvim ref the clone's workflow runs (`PLUGIN_REF`), nil when there is no workflow or no pin in it.
---@param s GHStats.Storage
---@return string|nil
function M.workflow_ref(s)
  local fd = io.open(M.workflow_path(s), "rb")
  if not fd then
    return nil
  end
  local text = fd:read("*a")
  fd:close()
  return text:match('PLUGIN_REF:%s*"([^"]+)"')
end

---Whether the clone's workflow runs another github_stats.nvim than this plugin's pin (`M.COLLECT_REF`).
---@param s GHStats.Storage
---@return boolean outdated
---@return string|nil ref what it runs now
function M.workflow_outdated(s)
  local ref = M.workflow_ref(s)
  return ref ~= nil and ref ~= M.COLLECT_REF, ref
end

---Rewrite the clone's workflow from this plugin's template (pinned to `M.COLLECT_REF`), commit and push it. Pushing a
---workflow file needs a token with the `workflow` scope (git's credential helper or `gh auth setup-git`).
---@param s GHStats.Storage
---@param on_done fun(ok: boolean, err: string|nil, pushed: boolean)
---@return nil
function M.update_workflow(s, on_done)
  local repo = M.repo_of(s)
  if not repo then
    on_done(false, "the clone's origin names no GitHub repository", false)
    return
  end
  local ok, err = require("github_stats.remote.create").write_workflow(s.dir, repo)
  if not ok then
    on_done(false, err, false)
    return
  end
  commit_and_push(
    s,
    ".github/workflows/" .. M.WORKFLOW_FILE,
    ("workflow: run github_stats.nvim and lib.nvim at %s"):format(M.COLLECT_REF),
    on_done
  )
end

-- -----------------------------------------------------------------------------------------------
-- The sync on start: at most once per `sync_on_start` minutes, remembered across sessions
-- -----------------------------------------------------------------------------------------------

---The clock the stamp is read and written with (seconds). Specs replace it.
M.now = os.time

---Where the time of the last sync attempt is kept: machine state, not data, so `stdpath("state")`.
---@return string
function M.stamp_file()
  return vim.fn.stdpath("state") .. "/github_stats.nvim-last-sync.json"
end

---When a sync of the clone at `s.dir` last ran (successful or not), nil when never (or another clone's did).
---@param s GHStats.Storage
---@return integer|nil
function M.last_sync(s)
  local parsed = require("lib.nvim.fs.json").read(M.stamp_file())
  if type(parsed) ~= "table" or parsed.dir ~= s.dir or type(parsed.time) ~= "number" then
    return nil
  end
  return parsed.time
end

---Remember that a sync of the clone at `s.dir` ran now. A stamp that cannot be written only costs the next start a sync.
---@param s GHStats.Storage
---@return nil
function M.mark_synced(s)
  pcall(function()
    vim.fn.mkdir(vim.fs.dirname(M.stamp_file()), "p")
    require("lib.nvim.fs.json").write(M.stamp_file(), { time = M.now(), dir = s.dir })
  end)
end

---Whether the sync on start is due: `sync_on_start` is not false and the last sync of this clone (in any session,
---successful or not) is at least `sync_on_start` minutes old. A stamp from the future (a clock set back) is due.
---@param s GHStats.Storage
---@return boolean
function M.start_sync_due(s)
  local minutes = s.sync_on_start
  if minutes == nil then
    minutes = s.pull_interval_minutes
  end
  if minutes == false then
    return false
  end
  if minutes == nil or minutes <= 0 then
    return true
  end
  local last = M.last_sync(s)
  if not last then
    return true
  end
  local age = M.now() - last
  return age < 0 or age >= minutes * 60
end

---After new data arrived: forget what was read before and bring the digests other programs read up to date.
---@return nil
local function after_new_data()
  pcall(function()
    require("github_stats.storage").invalidate()
  end)
  pcall(function()
    require("github_stats.digest").refresh_if_stale()
  end)
end

---Callers waiting for the sync that is running; nil while none runs. Two at once would race for git's index lock
---(the background cycle and a dashboard refresh), so a second caller waits for the first one's result instead.
---@type (fun(ok: boolean, err: string|nil, changed: boolean))[]|nil
local waiting = nil

---One sync: push a changed config.json, then pull. `quiet` reports failures only. While one runs, a second call
---gets that one's result.
---@param on_done? fun(ok: boolean, err: string|nil, changed: boolean)
---@param quiet? boolean
---@return nil
function M.sync(on_done, quiet)
  if waiting then
    if on_done then
      waiting[#waiting + 1] = on_done
    end
    return
  end
  waiting = {}
  if on_done then
    waiting[1] = on_done
  end
  local config = require("github_stats.config")
  local s = current
  local function finish(ok, err, changed)
    local callers = waiting or {}
    waiting = nil
    for _, cb in ipairs(callers) do
      pcall(cb, ok, err, changed)
    end
  end
  if not s or M.status(s) ~= "ready" then
    local reason = "no data repository in use (:GithubStats setup)"
    if not quiet then
      config.notify("[github-stats] " .. reason, "warn")
    end
    finish(false, reason, false)
    return
  end
  local copy = M.shadow(s)
  if copy then
    local reason = shadow_reason(s, copy)
    config.notify("[github-stats] " .. reason, "warn")
    finish(false, reason, false)
    return
  end
  M.push_config(s, function(ok_push, err_push, pushed)
    if not ok_push then
      config.notify(("[github-stats] Pushing config.json failed: %s"):format(err_push or "?"), "warn")
    end
    M.pull(s, function(ok, err, changed)
      -- Stamped whether it worked or not: a pull that fails every time (a clone git refuses to fast-forward) would
      -- otherwise cost every start its processes and a round trip again. The recurring cycle retries anyway.
      M.mark_synced(s)
      if not ok then
        config.notify(("[github-stats] Pulling %s failed: %s"):format(s.repo or s.dir, err or "?"), "warn")
      else
        if changed then
          after_new_data()
        end
        if not quiet then
          local what = changed and "new data pulled" or "already up to date"
          config.notify(
            ("[github-stats] %s: %s%s"):format(s.repo or s.dir, what, pushed and ", config.json pushed" or ""),
            "info"
          )
        end
      end
      finish(ok, err, changed)
    end)
  end)
end

---The data repository's name, read from the clone's `origin` when the state has none (a clone made by hand).
---@param s GHStats.Storage
---@return string|nil
function M.repo_of(s)
  if s.repo then
    return s.repo
  end
  local url = M.git.remote_url("origin", { dir = s.dir })
  if not url then
    return nil
  end
  local owner, name = vim.trim(url):match("github%.com[:/]([%w._-]+)/([%w._-]+)$")
  if not owner then
    return nil
  end
  return owner .. "/" .. name:gsub("%.git$", "")
end

---Start the workflow now (`gh workflow run`), instead of waiting for tomorrow's run.
---@param on_done fun(ok: boolean, err: string|nil)
---@return nil
function M.dispatch(on_done)
  local s = current
  local repo = s and M.repo_of(s)
  if not repo then
    on_done(false, "no data repository in use (:GithubStats setup)")
    return
  end
  if not require("github_stats.installed")("gh") then
    on_done(false, ("the GitHub CLI (gh) is not installed; start it on github.com/%s/actions"):format(repo))
    return
  end
  proc.exec({ "gh", "workflow", "run", M.WORKFLOW_FILE, "-R", repo }, nil, function(res)
    on_done(res.ok, res.ok and nil or proc.reason(res))
  end)
end

return M
