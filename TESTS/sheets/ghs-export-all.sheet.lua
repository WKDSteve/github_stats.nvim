-- Feature sheet: the export of all repositories as the user types it: the name completed with <Tab>, the Highlights in
-- the Markdown report, and a PDF that leaves no Markdown file behind. pdfport.nvim is a stand-in that writes what it is
-- given (a real PDF needs pandoc and a PDF engine).
return {
  id = "ghs.export-all",
  feature = "github_stats.export",
  title = ":GithubStats export: completed names, Highlights, and a PDF without a .md beside it",
  sizes = { { rows = 40, cols = 130 } },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot_three()
      _G.out = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(_G.out, "p")
      _G.text = function(name) return table.concat(vim.fn.readfile(_G.out .. "/" .. name), "\n") end
      package.preload["pdfport"] = function()
        return {
          can_create = function(kind) return kind == "markdown" end,
          create = function(o)
            vim.fn.writefile({ "%PDF-stand-in", o.text }, o.output)
            o.__callback({ status = "ok", path = o.output })
          end,
        }
      end]],
      note = "three repositories, an empty folder",
    },
    { input = ":GithubStats export me/b<Tab>", note = "complete a repository" },
    { wait = [[vim.fn.getcmdline() == "GithubStats export me/beta"]], note = "the configured name" },
    { input = " clones <C-r>=luaeval('_G.out')<CR>/beta.md<CR>", note = "export it" },
    { wait = [[vim.fn.filereadable(_G.out .. "/beta.md") == 1]], note = "the report is written" },

    { input = ":GithubStats export all both <C-r>=luaeval('_G.out')<CR>/all.md<CR>", note = "all of them, both metrics" },
    { wait = [[vim.fn.filereadable(_G.out .. "/all.md") == 1]], note = "the report is written" },
    { expect = [[_G.text("all.md"):find("## Highlights", 1, true) ~= nil]], note = "with the highlights" },
    {
      expect = [[_G.text("all.md"):find("me/gamma[^\n]*112 clones") ~= nil]],
      note = "the most cloned one, over the whole history",
    },
    { expect = [[_G.text("all.md"):find("me/beta[^\n]*18 views") ~= nil]], note = "and the most viewed one" },

    { lua = [[vim.fn.delete(_G.out .. "/all.md"); vim.fn.delete(_G.out .. "/beta.md")]] },
    { input = ":GithubStats export all both <C-r>=luaeval('_G.out')<CR>/all.pdf<CR>", note = "the same as a PDF" },
    { wait = [[vim.fn.filereadable(_G.out .. "/all.pdf") == 1]], note = "pdfport writes it" },
    { expect = [[_G.text("all.pdf"):find("## Highlights", 1, true) ~= nil]], note = "from the same report" },
    { expect = [[#vim.fn.readdir(_G.out) == 1]], note = "no Markdown file is left in the folder" },
  },
  judge = {},
  manual = { ":GithubStats export all both <file>.pdf with pdfport.nvim, pandoc and a PDF engine: the PDF reads well" },
}
