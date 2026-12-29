# GitHub Stats Dashboard Guide

Comprehensive guide for using the interactive dashboard.

## Table of Contents

- [Overview](#overview)
- [Opening the Dashboard](#opening-the-dashboard)
- [Navigation](#navigation)
- [Sorting and Filtering](#sorting-and-filtering)
- [Refresh Strategies](#refresh-strategies)
- [Keyboard Reference](#keyboard-reference)
- [Right-Click Context Menu](#right-click-context-menu)
- [Configuration](#configuration)
- [Performance Considerations](#performance-considerations)
- [Troubleshooting](#troubleshooting)

---

## Overview

The dashboard provides a unified view of all configured repositories with:

- Clones and views per repository over the active range, plus a totals line
- Visual trend indicators with sparklines
- Interactive sorting and filtering
- Auto-refresh (re-render only, never a fetch)
- Drill-down (`<CR>`) to a per-repository detail view with count and
  uniques sparklines

A repository with a referrer first seen within the last 7 days has `new: <referrer>` on its title
line (`+n` for further ones). The totals name the repository with the most views, not clones: clones
probably include CI checkouts, which GitHub does not tell apart, and the title says so.

Referrers and paths are collected and stored, but they are not otherwise part of the
dashboard — they have their own commands, `:GithubStats referrers` and
`:GithubStats paths`.

---

## Opening the Dashboard
```vim
" Basic usage
:GithubStats dashboard

" Open, then force a fetch (remote mode: pull); the bang attaches to the verb, not the subcommand
:GithubStats! dashboard
```

### Auto-Open on Startup:
```lua
require("github_stats").setup({
  dashboard = {
    auto_open = true,
  },
})
```

---

## Navigation

### Basic Movement

- `j` or `<Down>`: Move to next repository
- `k` or `<Up>`: Move to previous repository
- `<Enter>`: Show detailed statistics for selected repository

### Scrolling (for many repositories)

- `<C-d>`: Scroll down 10 lines (or by the count)
- `<C-u>`: Scroll up 10 lines (or by the count)
- `<C-f>`: Scroll down full page
- `<C-b>`: Scroll up full page
- `gg` / `G`: Jump to the first/last repository (`Ngg`/`NG` jumps to repository N)

`<Left>`, `<Right>`, `<PageUp>`, `<PageDown>`, `<Home>`, `<End>`, `h` and
`l` are deliberately mapped to `<Nop>` in the dashboard buffer: native
cursor movement fights the plugin's own selection state, so it is blocked
rather than left to race.

---

## Sorting and Filtering

### Caching

Stored metrics are read from disk once and kept in memory until something
changes them. Without that, every keypress in the dashboard re-read and
re-decoded the entire stored history of every configured repository.

The cache is dropped automatically whenever a fetch writes, a retention run
archives or prunes, or you press `r`. There is no time-based expiry — nothing
serves you stale data because a timer had not fired yet, and nothing re-reads
because one did.

`r` is therefore the way to pick up a change this Neovim did not make itself
(a fetch from another window, or another Neovim instance entirely).

### Colours

The dashboard defines its own highlight groups and links them to stock groups,
so colours follow whatever colourscheme you already use:

| Group | Default link |
|---|---|
| `GithubStatsHeader` | `Title` |
| `GithubStatsTotals` | `MoreMsg` |
| `GithubStatsStatus`, `GithubStatsKeyHint`, `GithubStatsLabel` | `Comment` |
| `GithubStatsRepo` | `Identifier` |
| `GithubStatsSelected` | `PmenuSel` |
| `GithubStatsValue` | `Number` |
| `GithubStatsSparkline` | `Special` |
| `GithubStatsTrendUp` | `DiagnosticOk` |
| `GithubStatsTrendDown` | `DiagnosticError` |
| `GithubStatsTrendFlat` | `Comment` |
| `GithubStatsSeparator` | `NonText` |

Override any of them with a single `:hi link` — the plugin's links are set
with `default = true`, so yours wins:

```lua
vim.api.nvim_set_hl(0, "GithubStatsTrendUp", { link = "DiffAdd" })
```

### Totals

The header's second line summarises the whole configured set over the active
range:

```
║  2 repos  2,540 clones  2,540 views  top:user/a                        ║
```

It follows the time range like everything else, so switching to `max` gives
all-time totals. No top repository is named while nothing has been viewed.

### Sparklines

Each entry's `Period:` line ends with a sparkline of daily clones over the
active range:

```
  Period:  2026-08-05 to 2026-08-24  ▆▂▆▂▅▁▅▁▄█▃▇▃▆▂▆▂▅▁▅
```

It is sampled to a fixed width, so a longer range compresses rather than
widening the entry. A repository with no data in range shows no sparkline.

### Trend

Each entry carries a trend arrow. It compares the **last 7 complete days
against the 7 before them** — the same fixed comparison whatever range is
displayed, so `⬆ +40%` means the same thing at `Range:7d` and at `Range:max`,
and sorting by `trend` orders comparable numbers.

The window is named in the header (`Trend:7d/7d`) and is configurable:

```lua
dashboard = {
  trend_window_days = 14, -- last 14 days vs the 14 before
}
```

It is measured back from **yesterday**, not today: today's data is always
incomplete and is excluded from every aggregation, so anchoring on today
would compare six days against seven and invent a decline.

`⬌ n/a` means neither window holds any data — a different statement from
`⬌ 0%`, which means genuinely flat. Repositories with `n/a` sort below all
others under `sort_by = "trend"`.

### Sort Criteria

Press `s` to cycle through:

1. **clones** - Sort by total clone count (descending)
2. **views** - Sort by total view count (descending)
3. **name** - Sort alphabetically
4. **trend** - Sort by percentage change (descending)

### Time Ranges

Press `t` to cycle through the fixed quick-access ranges:

1. **7d** - Last 7 days
2. **30d** - Last 30 days (default)
3. **90d** - Last 90 days
4. **max** - The maximum duration the stored data covers

Press `m` to jump straight to **max** without stepping through the cycle. It
also notifies the concrete window it resolved to, e.g.:

```
[github-stats] Time range: max (2025-03-04 to 2026-08-22, 172 days)
```

`max` applies no date filter at all, so it shows everything still on disk
after [retention](FEATURES/RETENTION.md) has compacted and pruned. `all` is an
accepted synonym (in `setup()` and at the `T` prompt); `max` is simply the
label the cycle and the `m` key use, and the one the header annotates with
the resolved span.

Whatever range is active, the header's status line prints the window it
actually resolved to:

```
║  Sort:clones  Range:max (2025-03-04 -> 2026-08-22, 172d)  Trend:7d/7d  ║
```

With nothing fetched yet it reads `(no data)`.

Press `T` to type an arbitrary range instead, via a prompt pre-filled with
the current value. Accepted forms:

| Form | Meaning |
|------|---------|
| `Nd` | N days back (e.g. `14d`) |
| `Nw` | N weeks back (e.g. `6w`) |
| `Nm` | N calendar months back (e.g. `3m`); day clamped to the month's length |
| `Ny` | N calendar years back (e.g. `2y`), i.e. `12 * N` months |
| `since:YYYY-MM-DD` | That date through today |
| `YYYY-MM-DD` | Same as `since:YYYY-MM-DD` |
| `all` / `max` | No filtering — the maximum stored duration |
| any [date preset](configurations/USER-DEFINED-DATE-PRESETS.md) name | Built-in (`this_month`, `this_year`, `last_quarter`, ...) or user-custom |

```vim
" Press T, then type one of:
14d
3m
since:2025-01-01
this_year
```

An unrecognized expression is rejected with an error notification and the
previous range stays in effect.

---

## Refresh Strategies

### Manual Refresh

- `r`: Drop the in-memory read cache and re-render from disk — no API call.
  Stored metrics are memoized (see below), so this is how you pick up a change
  another window wrote
- `R`: Force-fetch all repositories from the GitHub API (bypasses the fetch interval)
- `f`: Force-fetch only the selected repository from the GitHub API (bypasses the fetch interval)

In remote mode this machine never asks GitHub: `R`, `f` and the bang pull the data repository instead
(`:GithubStats fetch` starts the workflow).

### Auto-Refresh

While the dashboard is open it re-renders itself every
`refresh_interval_seconds`:

```lua
require("github_stats").setup({
  dashboard = {
    refresh_interval_seconds = 300, -- 5 minutes

    -- Layout and redraw. `header_width` is the content area between the
    -- header box's borders (72 fits an 80-column terminal and wastes half a
    -- wide monitor); `sparkline_width` is how many characters one row's
    -- daily breakdown gets; `render_debounce_ms` is the floor between two
    -- redraws — right for a local terminal, worth raising over a slow SSH
    -- connection where fewer, larger redraws read better.
    header_width       = 72,
    sparkline_width    = 24,
    render_debounce_ms = 50,
  },
})
```

The sparkline itself draws with Unicode block elements (`▁▂▃▄▅▆▇█`) only when
you have declared a Nerd Font via `vim.g.have_nerd_font`; otherwise it falls
back to an ASCII ramp (`.,-=+*#@`), chosen as a whole set so one row cannot
mix the two.

It **re-renders, it never fetches.** A dashboard left open would otherwise
hit the GitHub API every interval for data that cannot have changed — the
traffic API is a rolling 14-day window updated once a day. Fetching stays the
job of `R`, `f`, and the `fetch_interval_hours` gate. What the periodic
re-render does pick up is anything that reached disk meanwhile: a background
fetch, a `:GithubStats fetch` from another window, a retention run.

The timer is stopped and closed when the dashboard closes, on the same
teardown path as everything else (`q`, `<Esc>`, `:GithubStats! dashboard`'s
re-open cycle, wiping the buffer).

#### Disable auto-refresh:
```lua
refresh_interval_seconds = 0
```

A value that is not a number is ignored (no timer is started);
`:checkhealth github_stats` reports it. A value between `0` and `10` runs every
10 seconds, and `:checkhealth` warns about it — `0` is the only way to switch it off.

---

## Keyboard Reference

| Key | Action |
|-----|--------|
| `j` / `<Down>` | Navigate down |
| `k` / `<Up>` | Navigate up |
| `<C-d>` / `<C-u>` | Scroll 10 lines (or a given count) |
| `<C-f>` / `<C-b>` | Scroll full page (`N<C-f>` scrolls N pages) |
| `gg` / `G` | Jump to first/last repository (`Ngg`/`NG`: repository N) |
| `<Enter>` | Show detailed view |
| `r` | Drop the read cache and re-render from disk |
| `R` | Force-fetch all repositories |
| `f` | Force-fetch selected repository |
| `s` | Cycle sort criteria (clones → views → name → trend) |
| `t` | Cycle time range (7d → 30d → 90d → max) |
| `T` | Enter a custom time range (e.g. `3m`, `since:2025-01-01`) |
| `m` | Set the maximum time range (full stored history) |
| `?` | Show help overlay |
| `q` / `<Esc>` | Quit dashboard |

---

## Right-Click Context Menu

The dashboard buffer binds `<RightMouse>` to a context menu (drawn by
`ui.contextmenu`) mirroring
the keyboard reference above one-to-one: Show details, Cycle sort, Cycle
time range, Custom time range…, Maximum time range, Refresh dashboard,
Force-refresh all/selected, Export selected…. Right-click never offers
anything the keyboard doesn't already provide — it's just another way to
reach the same actions. A right click selects the repository it hits; on the
header and below the last repository the entries for a selected one are left
out.

Set `dashboard.menu.enable =
false` to disable the trigger and entries entirely:

```lua
require("github_stats").setup({
  dashboard = {
    menu = { enable = false },
  },
})
```

The entries are also available directly for scripting or for composing into
a host's own `<RightMouse>` dispatcher:

```lua
local items = require("github_stats.integrations.menu").items()
local sub = require("github_stats.integrations.menu").submenu() -- { name = "GitHub Stats", items = {…} } | nil
```

---

## Configuration

### Full Configuration Example
```lua
require("github_stats").setup({
  repos = {
    "username/repo1",
    "username/repo2",
    "username/repo3",
  },
  dashboard = {
    enabled = true,       -- gates auto_open and the health section only
    auto_open = false,
    refresh_interval_seconds = 300,
    sort_by = "views",    -- applied when the dashboard opens
    trend_window_days = 7,  -- trend = last N days vs the N before
    time_range = "30d",   -- "7d"/"30d"/"90d"/"max"/"all" or any T-prompt expression
    header_width = 72,    -- content width between the header box's borders
    border = "rounded",   -- window border ("single", "none", ...); "" follows 'winborder'
    sparkline_width = 24, -- characters of each entry's daily sparkline
    render_debounce_ms = 50,
    menu = {
      enable = true, -- right-click context menu (`ui.contextmenu`)
    },
    keybindings = {
      navigate_down = "j",
      navigate_up = "k",
      show_details = "<CR>",
      refresh_selected = "r",
      refresh_all = "R",
      force_refresh = "f",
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

### Custom Keybindings

Change default keybindings:
```lua
dashboard = {
  keybindings = {
    navigate_down = "<C-j>",  -- Use Ctrl+j instead of j
    navigate_up = "<C-k>",    -- Use Ctrl+k instead of k
    quit = "<C-q>",           -- Use Ctrl+q instead of q
  },
}
```

---

## Performance Considerations

### Many Repositories (50+)

The dashboard renders from the on-disk data written by the last fetch, read
through the memo described under [Caching](#caching) — so the cost of a
render is the layout, not the decode. There is no time-based expiry
anywhere in that path.

Rendering is debounced by `dashboard.render_debounce_ms` (default `50`), so
rapid re-renders — repeated `j`/`k`, a held key — don't each trigger a full
redraw. Raise it over a slow SSH connection, where fewer and larger redraws
read better.

#### Recommendations:
- Use longer refresh intervals (`refresh_interval_seconds = 600` for 10 minutes)
- Disable auto-refresh and refresh manually as needed
- Consider splitting repositories across multiple configurations

### Network Latency

Initial render may be slow if no data is cached locally.

#### Solutions:
- Run `:GithubStats fetch` before opening dashboard
- Keep background fetching enabled (the default)
- Use `auto_open = false` to prevent startup delay

---

## Troubleshooting

### Dashboard Won't Open

#### It does not open on startup

Auto-opening needs both switches:

```lua
dashboard = {
  enabled = true,
  auto_open = true,
}
```

`dashboard.enabled = false` only stops the auto-open (and skips the dashboard
health checks); `:GithubStats dashboard` opens the dashboard either way.

---

### No Repositories Visible

#### Error: "No repositories configured"
#### Solution:

```lua
repos = {
  "username/repo1",
  "username/repo2",
}
```

### Repository Shows "No Data"

#### Possible Causes:

1. Data not yet fetched
2. Repository name incorrect
3. Token lacks permissions

#### Solutions:

1. Press `f` to force-fetch the selected repository from GitHub (plain `r` only re-renders cached data, it won't fetch anything new)
2. Verify repository name in config.json
3. Check token has repo scope: `:GithubStats debug`

---
