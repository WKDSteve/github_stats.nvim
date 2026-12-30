---@module 'github_stats.installed'
---@brief Whether a program can be started by its name.
---@description
--- `executable()` says yes on Windows for a file of the current folder, which lib.nvim never starts: with a `gh.exe` in
--- the open project the data repository was cloned through a `gh` that is not there, instead of `git`. With a lib.nvim
--- that cannot tell the two apart it is `executable()`. Not remembered: the setup guide asks again after an install.

---@param name string
---@return boolean
return function(name)
  local ok, executable = pcall(require, "lib.nvim.cross.executable")
  if ok and type(executable.installed) == "function" then
    return executable.installed(name)
  end
  return vim.fn.executable(name) == 1
end
