-- TESTS/first_word_spec.lua -- surplus words are refused and nothing runs.
--
-- `:GithubStats compact dry-run now` must not fall through to a real compaction. Driven through the real
-- `:GithubStats` command; every command module is a recorder, so nothing is fetched, archived or written.

return function(H)
  local calls = {} ---@type string[]
  local names = { "fetch", "show", "summary", "referrers", "paths", "debug", "compact", "digest", "chart", "export" }
  names[#names + 1] = "diff"
  names[#names + 1] = "dashboard"

  local saved = {}
  for _, name in ipairs(names) do
    local module = "github_stats.bindings.usrcmds." .. name
    saved[module] = package.loaded[module]
    package.loaded[module] = {
      execute = function(args)
        calls[#calls + 1] = name .. "|" .. tostring(args and args.args)
      end,
    }
  end
  local registry = "github_stats.bindings.usrcmds"
  saved[registry] = package.loaded[registry]
  package.loaded[registry] = nil

  local notify = vim.notify
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.notify = function() end

  local ok, err = pcall(function()
    require(registry).setup()

    ---@param cmd string
    ---@return string
    local function run(cmd)
      calls = {}
      -- A refusal may surface as an error of the command; the recorded calls are the verdict.
      pcall(vim.cmd, cmd)
      vim.wait(20)
      return table.concat(calls, " ; ")
    end

    -- Controls: the declared words arrive, and an export path keeps its blanks.
    H.eq(run("GithubStats compact dry-run"), "compact|dry-run", "control: dry run")
    H.eq(run("GithubStats sync-nothing"), "", "control: unknown subcommand")
    H.eq(run("GithubStats export all clones my report.md"), "export|all clones my report.md", "path with a blank")

    for _, cmd in ipairs({
      "GithubStats compact dry-run now",
      "GithubStats fetch force now",
      "GithubStats summary clones views",
      "GithubStats referrers a/b 5 6",
      "GithubStats show a/b clones 2026-01-01 2026-02-01 extra",
      "GithubStats digest now",
      "GithubStats debug now",
      "GithubStats dashboard now",
    }) do
      H.eq(run(cmd), "", "surplus: nothing runs for " .. cmd)
    end
  end)

  vim.notify = notify
  for module, value in pairs(saved) do
    package.loaded[module] = value
  end
  package.loaded[registry] = saved[registry]
  pcall(vim.api.nvim_del_user_command, "GithubStats")
  H.ok(ok, tostring(err))
end
