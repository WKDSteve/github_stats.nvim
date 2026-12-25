-- TESTS/module_path_spec.lua -- scripts/github_stats.lua loads no module from the working directory. It starts in any repository, and
-- Lua's own search begins there (`./?.lua`): a module that lib.nvim in use does not have was taken from it. The lines
-- at the top of the script are those of testing.nvim (lua/testing/scaffold/templates/module_path.lua.tpl; its
-- conformance rule MODPATH-01 compares them). Runs the script in a child Neovim; the file in the way only leaves a
-- mark.

return function(H)
  local ok, eq = H.ok, H.eq
  local this = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")
  local repo = vim.fs.dirname(vim.fs.dirname(this:gsub("\\", "/")))
  local base = vim.fn.tempname():gsub("\\", "/")
  local work, mark = base .. "/work", base .. "/mark"
  -- a lib.nvim without a single module
  vim.fn.mkdir(base .. "/lib.nvim/lua/lib/nvim", "p")
  vim.fn.mkdir(work, "p")

  ---@param script string
  ---@param ... string
  ---@return vim.SystemCompleted
  local function run(script, ...)
    local argv = { vim.v.progpath, "-n", "-i", "NONE", "--headless", "-u", "NONE", "-l", script }
    return vim
      .system(vim.list_extend(argv, { ... }), {
        cwd = work,
        text = true,
        stdin = "",
        env = { LIB_NVIM_DIR = base .. "/lib.nvim", LUA_PATH = ";;" },
      })
      :wait(60000)
  end
  ---@return boolean
  local function marked()
    local there = vim.uv.fs_stat(mark) ~= nil
    os.remove(mark)
    return there
  end

  local done, err = pcall(function()
    for _, call in ipairs({ { "github_stats.lua", "report" } }) do
      local name = call[1]
      local script = repo .. "/scripts/" .. name
      local before = run(script, unpack(call, 2))
      local module = (before.stderr or ""):match("module '(lib%.[%w_%.]+)' not found")
      ok(module ~= nil, name .. " misses a module of lib.nvim: " .. tostring(before.stderr))

      local decoy = work .. "/" .. module:gsub("%.", "/") .. ".lua"
      vim.fn.mkdir(vim.fs.dirname(decoy), "p")
      vim.fn.writefile({ ("io.open(%q, 'w'):close()"):format(mark), "return {}" }, decoy)
      local plain = base .. "/plain.lua"
      vim.fn.writefile({ ("require(%q)"):format(module) }, plain)
      run(plain)
      ok(marked(), name .. ": Neovim finds " .. module .. " in the working directory by itself")

      local after = run(script, unpack(call, 2))
      eq(marked(), false, name .. ": and the script does not load it")
      eq(after.code, before.code, name .. ": it ends as without that file")
      vim.fn.delete(decoy)
    end
  end)
  vim.fn.delete(base, "rf")
  assert(done, err)
end
