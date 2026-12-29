# Configuration: `setup()` and `config.json`

- **Module:** `config/init.lua` (`init`, `get`, `get_repos`, `get_token`, `get_retention`, `get_notification_level`, `notify`), `config/DEFAULTS.lua`
- **Config:** `opts.config_dir` (default `stdpath('config')/lua/plugins/github-stats`), `opts.data_dir` (default `config_dir/data`), `opts.token_source` (default `"env"`), `opts.token_env_var` (default `"GITHUB_TOKEN"`), `opts.token_file`, `opts.notification_level` (default `"all"`), `opts.digest_dir` (default `stdpath("data")/github_stats.nvim`), `opts.digest_daily_days` (default `400`)
- **User guide:** [configurations/README.md](../configurations/README.md)

Two interchangeable configuration methods with a fixed precedence:
`setup({ ... })` opts (highest) over a `config.json` in `config_dir`
(created with the defaults on the first run) over
`config/DEFAULTS.lua`'s built-in defaults. The merge is done by
`lib.lua.config`, so a partial `setup()` table overrides only the keys it
names (a list is replaced as a whole). A key nobody knows or a value of the
wrong type is reported and left out, so the default applies.

The precedence is deliberately "explicit code beats generated file": the
plugin writes a `config.json` on first run, so a file always exists, and the
other order would make every `setup()` option unreachable as soon as the
plugin had run once.

`notification_level` (`"all"` / `"errors"` / `"silent"`) gates every
`config.notify()` call plugin-wide — `"errors"` shows only `warn`/`error`
level notifications, `"silent"` shows none (diagnostics remain available via
`:GithubStats debug`). It is the single gate; the background cycle's own
silence is a *default* noise level on top of it, not a second independent
switch.

Both directories are resolved once in `M.init()` and read back through
`M.get_config_dir()` / `M.get_storage_root()`; nothing else recomputes a
path. Data lives under `config_dir/data` unless `data_dir` says otherwise.

`storage` is not an option of this store either: `github_stats.init` resolves
it first (`github_stats.remote.resolve`), takes it out of the table like the
two paths, and in remote mode hands the clone of the data repository to
`M.init()` as `config_dir`. So in remote mode `config.json` is the data
repository's own (shared with every machine and the workflow), and the
`"file"` layer is that file. See [REMOTE.md](REMOTE.md).

## Every option

The values below are the defaults from `config/DEFAULTS.lua`. All of them can
be set in `setup()` or `config.json` (functions, as in `date_presets.custom`,
only in `setup()`). The dashboard keys and views are described in
[DASHBOARD.md](DASHBOARD.md), the presets in [DATE_PRESETS.md](DATE_PRESETS.md).

```lua
require("github_stats").setup({
  -- Repositories to track, "owner/name".
  repos = {},
  -- GitHub users whose public repositories are tracked in addition to `repos`.
  watch_users = {},

  -- Where the token comes from: "env" (the variable below) or "file" (the first
  -- line of `token_file`).
  token_source = "env",
  token_env_var = "GITHUB_TOKEN",

  -- One GitHub API request: timeout, and the largest response curl accepts.
  api_timeout_ms = 15000,
  api_max_response_bytes = 5 * 1024 * 1024,

  -- Hours between two full fetches. 0 or less: always due (the background cycle
  -- then runs hourly).
  fetch_interval_hours = 24,
  -- Repositories a fetch works on at once; below 1 counts as 4.
  max_parallel_fetches = 4,
  -- Pages of 100 repositories read for one watched user; later ones are not
  -- tracked.
  max_user_repo_pages = 30,

  -- "all" | "errors" (warnings and errors only) | "silent"
  notification_level = "all",
  -- Say "Fetch interval not elapsed" when a manual `fetch_all` without force is
  -- skipped. It has no effect on any other message.
  notify_fetch = true,
  -- Indicator while a manual fetch runs: "auto" | "notify" | "statusline" |
  -- "echo" | "fidget" | "float" | "kit" (lib.nvim.progress).
  progress_style = "auto",

  -- Days of daily values each digest file keeps per metric (at least 1).
  digest_daily_days = 400,

  -- The cycle that fetches (in remote mode: pulls) while Neovim runs.
  background = {
    enabled = true,          -- false: only manual fetches
    initial_delay_ms = 1000, -- delay before the first cycle after startup
  },

  retention = {
    enabled = true,   -- false: no automatic run; `:GithubStats compact` still works
    cutoff_days = 15, -- clones/views days older than this are archived (at least 14)
    prune_days = 15,  -- older referrers/paths snapshots are deleted, the newest stays
  },

  date_presets = {
    enabled = true, -- false: preset names are not accepted anywhere
    -- The built-in names that are offered and accepted: completion, `show`, `chart`
    -- and the dashboard's time range. A name struck from the list is unknown.
    builtins = {
      "today", "yesterday", "last_week", "last_month", "last_quarter",
      "last_year", "this_week", "this_month", "this_quarter", "this_year",
    },
    -- name -> function returning two "YYYY-MM-DD" strings (start, end).
    custom = {},
  },

  dashboard = {
    enabled = true,    -- gates `auto_open` and the health section, not `:GithubStats dashboard`
    auto_open = false, -- open the dashboard about a second after startup
    -- Redraw an open dashboard from the stored data every n seconds; 0 = never.
    -- A value between 1 and 9 runs every 10 s, and `:checkhealth` warns.
    refresh_interval_seconds = 300,
    sort_by = "views",    -- "clones" | "views" | "name" | "trend"
    time_range = "30d",   -- "7d", "4w", "3m", "1y", "max", "since:YYYY-MM-DD" or a preset name
    trend_window_days = 7, -- the trend arrow compares the last n complete days with the n before
    header_width = 72,     -- width inside the header box; 20 or less counts as 72
    border = "rounded",    -- border of the window; "" follows 'winborder', "none" shows no title either
    sparkline_width = 24,  -- characters of a row's daily sparkline
    render_debounce_ms = 50, -- minimum time between two redraws
    menu = {
      enable = true, -- false: the right-click menu stays empty
    },
    -- One key per action; "" leaves the action unmapped (<Esc> always quits).
    keybindings = {
      navigate_down = "j",
      navigate_up = "k",
      show_details = "<CR>",
      refresh_selected = "r", -- re-read the stored data, no API request
      refresh_all = "R",      -- fetch every repository
      force_refresh = "f",    -- fetch the selected repository
      cycle_sort = "s",
      cycle_time_range = "t",
      custom_time_range = "T",
      max_time_range = "m",
      show_help = "?",
      quit = "q",
    },
  },
})
```
