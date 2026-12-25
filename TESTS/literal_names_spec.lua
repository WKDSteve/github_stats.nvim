---@diagnostic disable: undefined-global, duplicate-set-field

-- A folder or file may really be called "$NAME". Neovim's `vim.fs.normalize`/`vim.fs.dir` replace that by the
-- environment variable of the same name, and the action hits another folder. What the user types or configures
-- ("~", "$VAR") is resolved, exactly once.
--
-- No process is started: `remote.proc.exec` is replaced, no GitHub repository is touched.

describe("a name with a $", function()
  local VAR = "GHSTATS_LITERAL_NAME"
  local tmp, literal, other
  local saved = {}

  ---@param path string
  ---@param text string
  local function put(path, text)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile({ text }, path)
  end

  before_each(function()
    for _, name in ipairs(vim.tbl_keys(package.loaded)) do
      if name:match("^github_stats") then
        saved[name] = package.loaded[name]
        package.loaded[name] = nil
      end
    end
    tmp = vim.fs.normalize(vim.fn.tempname())
    literal, other = tmp .. "/$" .. VAR, tmp .. "/val"
    vim.fn.mkdir(literal, "p")
    vim.fn.mkdir(other, "p")
    -- the cwd is a resolved path: the temp folder may be behind a link
    tmp = vim.fs.normalize(vim.uv.fs_realpath(tmp) or tmp, { expand_env = false })
    literal, other = tmp .. "/$" .. VAR, tmp .. "/val"
    vim.env[VAR] = "val"
  end)

  after_each(function()
    vim.env[VAR] = nil
    for _, name in ipairs(vim.tbl_keys(package.loaded)) do
      if name:match("^github_stats") then
        package.loaded[name] = nil
      end
    end
    for name, mod in pairs(saved) do
      package.loaded[name] = mod
    end
    saved = {}
    vim.fn.delete(tmp, "rf")
  end)

  describe("remote.create", function()
    it("takes the history over from the folder itself", function()
      put(literal .. "/data/me_x/a.json", "mine")
      put(other .. "/data/me_x/foreign.json", "foreign")
      local copied, err = require("github_stats.remote.create").copy_tree(literal, tmp .. "/new")
      assert.is_nil(err)
      assert.equals(1, copied)
      assert.same({ "mine" }, vim.fn.readfile(tmp .. "/new/data/me_x/a.json"))
      assert.equals(0, vim.fn.filereadable(tmp .. "/new/data/me_x/foreign.json"))
    end)

    it("takes back what it wrote there when GitHub refuses", function()
      put(other .. "/README.md", "foreign")
      local proc = require("github_stats.remote.proc")
      local real = proc.exec
      proc.exec = function(cmd, _, on_done)
        local refused = cmd[1] == "gh" or vim.tbl_contains(cmd, "get-url")
        on_done({ ok = not refused, code = refused and 1 or 0, stdout = "", stderr = refused and "refused" or "" })
      end
      local ok = require("github_stats.remote.create").create({ repo = "me/data", dir = literal })
      proc.exec = real
      assert.is_false(ok)
      assert.same({}, vim.fn.readdir(literal))
      assert.same({ "foreign" }, vim.fn.readfile(other .. "/README.md"))
    end)

    it("finds the templates of a plugin that is installed there", function()
      local source = vim.fn.readfile(vim.api.nvim_get_runtime_file("lua/github_stats/remote/create.lua", false)[1], "b")
      local path = literal .. "/lua/github_stats/remote/create.lua"
      put(path, "")
      vim.fn.writefile(source, path, "b")
      assert.equals(literal, assert(loadfile(path))().plugin_root())
    end)
  end)

  describe("the storage folder", function()
    it("is the stored one, not the one the variable names", function()
      assert.equals(literal, require("github_stats.remote").resolve({}, { dir = literal }).dir)
    end)

    it("is the default one, not the one the variable names", function()
      local remote = require("github_stats.remote")
      remote.default_dir = function()
        return literal
      end
      assert.equals(literal, remote.resolve({}, {}).dir)
    end)

    it("typed in the options resolves ~ and $VAR, once", function()
      local remote = require("github_stats.remote")
      vim.env[VAR .. "_BASE"] = literal
      local dir = remote.resolve({ storage = { dir = "$" .. VAR .. "_BASE/x" } }, {}).dir
      vim.env[VAR .. "_BASE"] = nil
      assert.equals(literal .. "/x", dir)
      assert.equals(other, remote.resolve({ storage = { dir = literal } }, {}).dir)
      assert.equals(vim.fs.normalize("~/x"), remote.resolve({ storage = { dir = "~/x" } }, {}).dir)
    end)

    it("is where the configuration is read and the history is kept", function()
      put(literal .. "/config.json", '{"repos":["me/mine"]}')
      vim.fn.mkdir(literal .. "/.git", "p")
      put(other .. "/config.json", '{"repos":["me/foreign"]}')
      local remote = require("github_stats.remote")
      remote.state_file = function()
        return tmp .. "/state.json"
      end
      assert.is_true(remote.write_state({ mode = "remote", repo = "me/data", dir = literal }))
      require("github_stats.background").start = function() end
      assert.is_true(require("github_stats").reload_storage())
      local config = require("github_stats.config")
      assert.same({ "me/mine" }, config.get().repos)
      assert.equals(literal .. "/data", config.get_storage_root())
    end)

    it("typed as config_dir still resolves $VAR", function()
      local config = require("github_stats.config")
      assert.is_true((config.init({ config_dir = literal })))
      assert.equals(other, vim.fs.normalize(config.get_config_dir(), { expand_env = false }))
    end)
  end)

  describe("export", function()
    local cwd, uis, confirm, dialog

    before_each(function()
      cwd, uis = vim.uv.cwd(), vim.api.nvim_list_uis
      dialog = require("lib.nvim.ui.dialog")
      confirm = dialog.confirm
      require("github_stats.config").notify = function() end
      require("github_stats.analytics").query_metric = function()
        return { daily_breakdown = { ["2026-01-01"] = { count = 1, uniques = 1 } } }, nil
      end
    end)

    after_each(function()
      vim.uv.chdir(cwd)
      vim.api.nvim_list_uis, dialog.confirm = uis, confirm
    end)

    it("overwrites the file it asked about", function()
      put(literal .. "/x.csv", "old")
      put(other .. "/x.csv", "foreign")
      vim.api.nvim_list_uis = function()
        return { {} }
      end
      local question
      dialog.confirm = function(opts)
        question = opts.question
        opts.on_answer("Overwrite", 2)
      end
      -- not nvim_set_current_dir: that resolves the name itself
      vim.uv.chdir(literal)
      require("github_stats.bindings.usrcmds.export").execute({ args = "me/x clones x.csv" })
      assert.truthy(vim.fs.normalize(question, { expand_env = false }):find(literal .. "/x.csv", 1, true))
      assert.same({ "foreign" }, vim.fn.readfile(other .. "/x.csv"))
      assert.are_not.same({ "old" }, vim.fn.readfile(literal .. "/x.csv"))
    end)

    it("resolves $VAR in a typed path, once", function()
      vim.env[VAR .. "_BASE"] = literal
      require("github_stats.bindings.usrcmds.export").execute({ args = "me/x clones $" .. VAR .. "_BASE/new.csv" })
      vim.env[VAR .. "_BASE"] = nil
      assert.equals(1, vim.fn.filereadable(literal .. "/new.csv"))
      assert.equals(0, vim.fn.filereadable(other .. "/new.csv"))
    end)
  end)
end)
