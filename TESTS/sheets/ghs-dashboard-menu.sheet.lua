-- Feature sheet: a real right click on the dashboard. The menu acts on the repository under the pointer, not on the one
-- that was selected before. menu_click_spec.lua checks the entries one by one; here the menu itself is on the screen.
return {
  id = "ghs.dashboard-menu",
  feature = "github_stats.dashboard",
  title = "Right click on the dashboard: a menu for the repository under the pointer",
  sizes = { { rows = 40, cols = 130 } },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); vim.o.mouse = "a"; _G.boot_three({ sort_by = "clones" })]],
      note = "three repositories",
    },
    { keys = ":GithubStats dashboard<CR>", note = "open the dashboard" },
    { wait = [[_G.order() == "alpha gamma beta"]], note = "alpha is selected" },
    {
      lua = [[local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
      local row
      for i, line in ipairs(lines) do if line:find("me/beta", 1, true) then row = i end end
      local p = vim.fn.screenpos(0, row, 5)
      vim.api.nvim_input_mouse("right", "press", "", 0, p.row - 1, p.col - 1)
      vim.api.nvim_input_mouse("right", "release", "", 0, p.row - 1, p.col - 1)]],
      note = "right click on beta, the last one",
    },
    { wait = [[_G.floattext():find("Show details", 1, true)]], note = "the menu is open" },
    { expect = [[_G.floattext():find("Force-refresh selected repository", 1, true) ~= nil]], note = "with its entries" },
    { keys = "<CR>", note = "take the first: Show details" },
    { wait = [[_G.floattext():find("GitHub Stats: me/beta", 1, true)]], note = "the details of beta" },
    { expect = [[not _G.floattext():find("GitHub Stats: me/alpha", 1, true)]], note = "not of alpha" },
    { expect = [[#_G.calls("curl") == 0]], note = "nothing was fetched" },
  },
  judge = { "the menu opens at the pointer and reads well" },
  manual = {},
}
