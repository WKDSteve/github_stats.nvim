-- TESTS/sheets/fixtures/start_setup_first.lua -- the startup of ghs-setup-guide-first.sheet.lua (`-c luafile ...`): the
-- first start on the very first machine. Nothing is decided, and the login has no data repository yet: the stand-in for
-- `gh` makes it, as the local bare repository `_G.origin`.
dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
_G.fake_github()
local base = vim.fn.tempname()
vim.fn.mkdir(base, "p")
_G.origin = base .. "/origin.git"
vim.fn.writefile({ _G.origin }, _G.fake_state .. "/first_machine.txt")
-- the plugin commits as the user; a throwaway one, whatever git knows on this machine
vim.env.GIT_CONFIG_GLOBAL = _G.fake_state .. "/gitconfig"
vim.fn.writefile({}, vim.env.GIT_CONFIG_GLOBAL)
for _, who in ipairs({ "AUTHOR", "COMMITTER" }) do
  vim.env["GIT_" .. who .. "_NAME"] = "sheet"
  vim.env["GIT_" .. who .. "_EMAIL"] = "sheet@example.test"
end
require("github_stats").setup({ token_source = "file", token_file = _G.token_file })
