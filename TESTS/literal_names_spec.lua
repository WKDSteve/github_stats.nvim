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
end)
