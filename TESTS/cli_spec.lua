---@diagnostic disable: undefined-global

-- Specs for github_stats.cli -- the commands of scripts/github_stats.lua.
--
-- `github_stats.api` is replaced in package.loaded, so no request leaves the machine. Every run uses its own
-- --config-dir and --digest-dir below a temp folder: the history, config.json, the digests -- and root.json stays
-- untouched, which is one of the things checked here.

describe("cli", function()
  local cli, tmp, real_api, real_stdout, real_stderr, out, err, responder
  local saved_token, visibility, listed

  ---@param argv string[]
  ---@return integer code
  local function run(argv)
    out, err = {}, {}
    io.stdout = {
      write = function(_, ...)
        for _, v in ipairs({ ... }) do
          out[#out + 1] = tostring(v)
        end
      end,
    }
    io.stderr = {
      write = function(_, ...)
        for _, v in ipairs({ ... }) do
          err[#err + 1] = tostring(v)
        end
      end,
    }
    local ok, code = pcall(cli.run, argv)
    io.stdout, io.stderr = real_stdout, real_stderr
    assert(ok, tostring(code))
    return code
  end

  ---@return string
  local function stdout()
    return table.concat(out)
  end

  ---@return string
  local function stderr()
    return table.concat(err)
  end

  ---@param extra string[]
  ---@return string[]
  local function args(extra)
    local a = { "--config-dir=" .. tmp .. "/cfg", "--digest-dir=" .. tmp .. "/dig" }
    vim.list_extend(a, extra)
    return a
  end

  before_each(function()
    real_stdout, real_stderr = io.stdout, io.stderr
    saved_token = vim.env.GITHUB_TOKEN
    vim.env.GITHUB_TOKEN = "spec-token"
    responder = function()
      return { count = 3, uniques = 2, clones = {}, views = {} }, nil
    end
    visibility = {}
    listed = function()
      return {}, nil, {}, true
    end
    real_api = package.loaded["github_stats.api"]
    package.loaded["github_stats.api"] = {
      fetch_metric_async = function(repo, metric, callback)
        vim.schedule(function()
          callback(responder(repo, metric))
        end)
      end,
      get_visibility = function(repo, callback)
        local state = visibility[repo] or "failed"
        callback(state, state == "public" and { name = repo, id = 1, fork = false, archived = false } or nil)
      end,
      list_user_repos = function(user, callback)
        callback(listed(user))
      end,
    }
    for _, name in ipairs({
      "github_stats.config",
      "github_stats.storage",
      "github_stats.analytics",
      "github_stats.retention",
      "github_stats.digest",
      "github_stats.fetcher",
      "github_stats.repo_discovery",
      "github_stats.repo_manifest",
      "github_stats.cli",
    }) do
      package.loaded[name] = nil
    end
    tmp = vim.fn.tempname()
    cli = require("github_stats.cli")
  end)

  after_each(function()
    io.stdout, io.stderr = real_stdout, real_stderr
    vim.env.GITHUB_TOKEN = saved_token
    package.loaded["github_stats.api"] = real_api
    vim.fn.delete(tmp, "rf")
  end)

  it("does not take a curl of the current folder for an installed one", function()
    -- `executable()` says yes for it on Windows, lib.nvim never starts it
    local lib = "lib.nvim.cross.executable"
    local real, executable = package.loaded[lib], vim.fn.executable
    package.loaded[lib] = setmetatable({
      installed = function()
        return false
      end,
    }, { __index = require(lib) })
    vim.fn.executable = function()
      return 1
    end
    local ok, code = pcall(run, args({ "collect" }))
    package.loaded[lib], vim.fn.executable = real, executable
    assert(ok, code)
    assert.equals(3, code)
    assert.matches("curl not found", stderr())
  end)

  describe("scripts/github_stats.lua", function()
    ---Run the script of a copy of the plugin in a child Neovim.
    ---@param root string the copy
    ---@param argv string[]
    local function child(root, argv)
      local cmd = { vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "-n", "-l", root .. "/scripts/github_stats.lua" }
      vim.list_extend(cmd, argv)
      local lib = vim.api.nvim_get_runtime_file("lua/lib/nvim/init.lua", false)[1]
      local lib_dir = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(lib)))))
      return vim.system(cmd, { text = true, env = { LIB_NVIM_DIR = lib_dir, NVIM = "" } }):wait(60000)
    end

    ---A copy of lua/ and scripts/ below `root`.
    ---@param root string
    local function copy_plugin(root)
      local here = vim.fs.dirname(vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, "S").source:sub(2))))
      for _, sub in ipairs({ "lua", "scripts" }) do
        for name, kind in vim.fs.dir(here .. "/" .. sub, { depth = 10 }) do
          local from, to = here .. "/" .. sub .. "/" .. name, root .. "/" .. sub .. "/" .. name
          if kind == "directory" then
            vim.fn.mkdir(to, "p")
          else
            vim.fn.mkdir(vim.fs.dirname(to), "p")
            vim.fn.writefile(vim.fn.readfile(from, "b"), to, "b")
          end
        end
      end
    end

    it("hands the arguments to the module and exits with its code, also from a folder with a comma", function()
      local root = tmp .. "/a,b"
      copy_plugin(root)
      local help = child(root, { "help" })
      assert.equals(0, help.code, help.stderr)
      assert.matches("usage:", help.stdout)
      local bad = child(root, { "collect", "--bogus" })
      assert.equals(2, bad.code)
      assert.matches("unknown option %-%-bogus", bad.stderr)
    end)
  end)

  describe("parse", function()
    it("reads the command, flags and values", function()
      local opts = assert(cli.parse({ "collect", "--force", "--repos=a/b, c/d", "--timeout=30", "--format=json" }))
      assert.equals("collect", opts.command)
      assert.is_true(opts.force)
      assert.same({ "a/b", "c/d" }, opts.repos)
      assert.equals(30, opts.timeout_s)
      assert.equals("json", opts.format)
    end)

    it("refuses what it does not know, by name", function()
      local _, e1 = cli.parse({ "collect", "--bogus" })
      assert.matches("unknown option %-%-bogus", e1)
      local _, e2 = cli.parse({ "report", "--repos=notarepo" })
      assert.matches("not owner/name", e2)
      local _, e3 = cli.parse({ "collect", "--timeout=0" })
      assert.matches("whole number", e3)
      local _, e4 = cli.parse({ "report", "--format=xml" })
      assert.matches("text or json", e4)
      local _, e5 = cli.parse({ "report", "extra" })
      assert.matches("unexpected argument extra", e5)
      local _, e6 = cli.parse({ "collect", "--token-env=NOT-A-NAME" })
      assert.matches("not an environment variable name", e6)
    end)
  end)

  describe("--token-env", function()
    it("reads the token from that variable, whatever config.json says (the workflow's GH_STATS_TOKEN)", function()
      vim.env.GITHUB_TOKEN = nil
      vim.env.GHS_SPEC_TOKEN = "from-the-secret"
      local code = run(args({ "collect", "--force", "--repos=owner/alpha", "--token-env=GHS_SPEC_TOKEN" }))
      vim.env.GHS_SPEC_TOKEN = nil
      assert.equals(0, code, stderr())
      assert.equals(1, vim.fn.isdirectory(tmp .. "/cfg/data/owner_alpha"))
    end)
  end)

  describe("run", function()
    it("prints the usage: exit 0 for help, 2 without a command or for an unknown one", function()
      assert.equals(0, run({ "help" }))
      assert.matches("usage:", stdout())
      assert.equals(2, run({}))
      assert.matches("usage:", stderr())
      assert.equals(2, run({ "fetchall" }))
      assert.matches("unknown command fetchall", stderr())
    end)

    it("--help and -h print the usage on stdout (exit 0), also behind a command that then does not run", function()
      for _, argv in ipairs({ { "--help" }, { "-h" }, { "collect", "--help" }, { "-h", "collect" } }) do
        assert.equals(0, run(argv), table.concat(argv, " "))
        assert.matches("usage:", stdout())
        assert.equals("", stderr())
      end
      vim.env.GITHUB_TOKEN = nil
      assert.equals(0, run(args({ "collect", "--repos=owner/alpha", "--help" })))
      assert.equals(0, vim.fn.isdirectory(tmp .. "/cfg/data/owner_alpha"))
    end)

    it("collect without a token is a configuration error (exit 2) and fetches nothing", function()
      vim.env.GITHUB_TOKEN = nil
      assert.equals(2, run(args({ "collect", "--repos=owner/alpha" })))
      assert.matches("no GitHub token", stderr())
      assert.equals(0, vim.fn.isdirectory(tmp .. "/cfg/data/owner_alpha"))
    end)

    it("collect fetches, writes the digests and leaves root.json alone (exit 0)", function()
      local root = require("github_stats.digest").root_path()
      local before = vim.fn.filereadable(root) == 1 and vim.fn.readfile(root) or nil

      assert.equals(0, run(args({ "collect", "--force", "--repos=owner/alpha,owner/beta", "--format=json" })))
      local result = vim.json.decode(stdout())
      assert.equals(8, result.fetched)
      assert.same({}, result.errors)
      assert.same({ "owner/alpha", "owner/beta" }, result.digest.written)
      assert.is_false(result.root_written)
      assert.equals(1, vim.fn.filereadable(tmp .. "/dig/digest/owner_alpha.json"))

      local after = vim.fn.filereadable(root) == 1 and vim.fn.readfile(root) or nil
      assert.same(before, after)
    end)

    it("collect reports a failed metric on stderr and exits 1, the rest is still stored", function()
      responder = function(repo)
        if repo == "owner/beta" then
          return nil, "boom"
        end
        return { count = 1, uniques = 1, clones = {}, views = {} }, nil
      end
      assert.equals(1, run(args({ "collect", "--force", "--repos=owner/alpha,owner/beta", "--quiet" })))
      assert.matches("fetched 4 metrics, 4 errors", stdout())
      assert.matches("owner/beta/clones: boom", stderr())
      assert.equals(1, vim.fn.filereadable(tmp .. "/dig/digest/owner_alpha.json"))
    end)

    it("collect inside the interval fetches nothing and says why (exit 0)", function()
      assert.equals(0, run(args({ "collect", "--force", "--repos=owner/alpha" })))
      assert.equals(0, run(args({ "collect", "--repos=owner/alpha" })))
      assert.matches("nothing fetched", stdout())
    end)

    it("collect rebuilds a stale digest first, also when the interval keeps it from fetching", function()
      assert.equals(0, run(args({ "collect", "--force", "--repos=owner/alpha" })))
      -- the other machine fetched: the digest names an older fetch than the (synced) history has
      local file = tmp .. "/dig/digest/owner_alpha.json"
      local doc = vim.json.decode(table.concat(vim.fn.readfile(file), "\n"))
      doc.fetched = "2000-01-01T00:00:00Z"
      vim.fn.writefile({ vim.json.encode(doc) }, file)

      assert.equals(0, run(args({ "collect", "--repos=owner/alpha", "--format=json" })))
      local result = vim.json.decode(stdout())
      assert.equals(0, result.fetched, "inside the interval nothing is fetched")
      assert.same({ "owner/alpha" }, result.refreshed)
      local rebuilt = vim.json.decode(table.concat(vim.fn.readfile(file), "\n"))
      assert.are_not.equal("2000-01-01T00:00:00Z", rebuilt.fetched)
    end)

    it("collect writes down what it found, and a machine that only has the files tracks it", function()
      vim.fn.mkdir(tmp .. "/cfg", "p")
      vim.fn.writefile({ '{ "repos": ["owner/alpha", "owner/secret"], "watch_users": ["acme"] }' }, tmp .. "/cfg/config.json")
      visibility = { ["owner/alpha"] = "public", ["owner/secret"] = "private" }
      listed = function()
        return { "acme/app" }, nil, { { name = "acme/app", id = 4, fork = false, archived = false } }, true
      end
      assert.equals(0, run(args({ "collect", "--force" })), stderr())

      for _, name in ipairs({ "github_stats.config", "github_stats.repo_manifest", "github_stats.digest", "github_stats.cli" }) do
        package.loaded[name] = nil
      end
      cli = require("github_stats.cli")
      assert.equals(0, run(args({ "report", "--format=json" })))
      local names = vim.tbl_map(function(d)
        return d.repo
      end, vim.json.decode(stdout()).repos)
      assert.same({ "owner/alpha", "owner/secret", "acme/app" }, names)

      local manifest = require("github_stats.repo_manifest")
      assert.is_true(manifest.is_public("owner/alpha"))
      assert.is_true(manifest.is_public("acme/app"))
      assert.is_false(manifest.is_public("owner/secret"))
      assert.is_nil(table.concat(vim.fn.readfile(manifest.path())):find("secret", 1, true))
    end)

    it("report prints the history as the digest computes it, and names a repository without one", function()
      assert.equals(0, run(args({ "collect", "--force", "--repos=owner/alpha" })))
      assert.equals(0, run(args({ "report", "--repos=owner/alpha,owner/never", "--format=json" })))
      local result = vim.json.decode(stdout())
      assert.equals(1, #result.repos)
      assert.equals("owner/alpha", result.repos[1].repo)
      assert.same({ "owner/never" }, result.skipped)

      assert.equals(0, run(args({ "report", "--repos=owner/alpha,owner/never" })))
      assert.matches("owner/alpha", stdout())
      assert.matches("no history yet: owner/never", stdout())
    end)
  end)
end)
