# TESTS

A busted-style suite (`describe`/`it`/`before_each`, busted assertions) run by
[testing.nvim](https://github.com/WKDSteve/testing.nvim). Every file under
`TESTS/` ending in `_spec.lua` is picked up automatically — there is no
aggregator to register a new file in. The configuration (one nvim per spec
file, the guards and what they let through) is `.testing.lua`.

## Running

```sh
scripts/test.sh                       # every spec under TESTS/
scripts/test.sh --file api            # spec files whose name contains "api"
scripts/test.sh --json ir.json        # also write the machine-readable result
```

`scripts/test.sh` starts testing.nvim under its own `NVIM_APPNAME` (default
`github_stats-tests`), so the run has its own `stdpath("config"/"data"/"state")`
and cannot touch the developer's real Neovim directories — the digest's
`root.json`, for one, defaults to a place under `stdpath("data")`. Its header
documents how it finds the checkouts the suite needs and in what order:

| Dependency      | Env var            | Fallbacks                                      |
| --------------- | ------------------ | ---------------------------------------------- |
| `testing.nvim`  | `TESTING_NVIM_DIR` | `.deps/testing.nvim`, then `../testing.nvim`   |
| `lib.nvim`      | `LIB_NVIM_DIR`     | `.deps/lib.nvim`, then `../lib.nvim`           |
| `ui.nvim`       | `UI_NVIM_DIR`      | `.deps/ui.nvim`, then `../ui.nvim`             |

All three are hard dependencies here, not optional ones: most modules
`require("lib.*")` directly, `github_stats/init.lua` pulls in `ui.contextmenu`
at module level the instant anything requires `github_stats`, and testing.nvim
is the runner itself. `.github/workflows/ci.yml` checks all three out under
`.deps/`.

Two cases (`dashboard_spec.lua` "initializes with default values" and
`integration/dashboard_flow_spec.lua` "opens, navigates, and closes
successfully") assert nothing; `.testing.lua` sets `assertions = "warn"` so the
runner reports them instead of failing the run.

## No network, ever

Nothing in this suite talks to github.com. Every path that would issue a
request is cut at a seam that is replaced in `package.loaded` *before* the
module under test is required:

- `lib.nvim.net.curl` — replaced in `api_spec.lua` (async `fetch_raw`, under the
  real `lib.nvim.net.github`, which is reloaded on top of the fake) and in
  `health_spec.lua` (blocking `fetch_raw_blocking`), so the request/response
  contract is scripted rather than performed.
- `github_stats.api` — replaced in `fetcher_spec.lua`, `background_spec.lua`
  and `usrcmds_spec.lua`.
- `github_stats.fetcher` — replaced wherever a force-refresh is triggered
  (`dashboard_actions_spec.lua`, `dashboard_lifecycle_spec.lua`,
  `bindings_spec.lua`).

The only subprocesses any spec starts are local, not requests: `curl
--version` from `health.lua`'s dependency check, and `git remote get-url
origin` from `statusline.lua`'s directory→slug resolution (`statusline_spec.lua`
runs it for real, against this checkout's own origin, skipping the case
outright wherever that isn't a `github.com` remote).

`health_spec.lua` additionally replaces `github_stats.config` wholesale,
because the real `check_config()` calls `config.init()` with no arguments,
which resolves to the *user's own* `stdpath("config")` directory.

## What is covered

| Spec | Subject |
| --- | --- |
| `analytics_spec.lua` | `analytics`: `parse_time_range`, `count_days`, `trend_over`, `get_history_span`, `compute_highlights` |
| `analytics_query_spec.lua` | `analytics`: `query_metric` (validation, dedup per day, "today is incomplete", date/`time_range` filtering), `query_all_repos`, `get_top_referrers`/`get_top_paths`, `rollup_weekly`/`rollup_monthly` |
| `api_spec.lua` | `api`: input validation, endpoint/header/timeout construction, the "HTTP 200 with a `message` body is an error" rule, `fetch_all_metrics`, `list_user_repos` pagination (short page, per-page failure, page cap), `get_rate_limit` |
| `background_spec.lua` | `background`: the enable gate, initial delay and poll interval derivation, idempotent `start`/`stop`, and one cycle with and without `watch_users`. Plus `repo_discovery`: dedup across users, per-user error map |
| `bindings_spec.lua` | `bindings/keymaps` (every configurable and fixed key, the `<Nop>` blocks, disabling with `""`, each action's effect), `bindings/autocmds` (the VimEnter handler and `dashboard.auto_open`), `github_stats.setup()`, `integrations/menu` (gating, entries, every callback), `bindings/usrcmds/utils` |
| `config_spec.lua` | `config`: custom `config_dir`, `get_repos()` handing out a copy |
| `dashboard_spec.lua` | dashboard state defaults from config, sorting/navigation, the auto-refresh timer's on/off switch |
| `dashboard_state_spec.lua` | `dashboard/state` (scroll limits, clamping, selection, render throttle, `clear_state`, and every "no state yet" guard) and `dashboard/movement` (counts, bounds, auto-scroll) |
| `dashboard_actions_spec.lua` | `dashboard/actions` (sort/range cycles incl. counts and unknown values, the custom-range prompt, `set_max_time_range`, force refresh) and `dashboard/detail` (both metrics, one missing, neither) |
| `dashboard_lifecycle_spec.lua` | `dashboard/init`: `open`/`close`, the single-buffer guarantee, teardown via BufWipeout, the render debounce, the auto-refresh timer handle |
| `dashboard_render_spec.lua` | the rendered buffer: line budget, index↔line round trip, header box, trend, sparkline, totals, key hints, highlights |
| `date_presets_spec.lua` | `date_presets`: the builtin resolvers, `M.list()`'s catalogue, custom presets, and every way `resolve()` refuses |
| `diff_spec.lua` | `diff`: period parsing (`YYYY-MM`/`YYYY`), day filtering, percentage change wording (`+50.0%`, `±0.0%`, `+∞`), `format_comparison` |
| `digest_spec.lua` | `digest`: building from a fixture history (windows, trend, daily series and its bound, referrers/paths incl. "unknown is not empty"), the write rules (atomic, changed-only, only the asked repositories, `root.json` at the default place), `stale`/`refresh_if_stale`, deferred and never-raising `write_later`, both in short steps (timers run while one history is read, a fetch landing between two reads), `:GithubStats digest` in the same steps and what it reports, no token in the output, and that probing it loads neither `ui.nvim` nor the dashboard |
| `export_spec.lua` | `export`: parent-directory creation, the CSV/Markdown/summary writers' own output, `format_number`, the pdfport gate and the PDF path |
| `fetcher_spec.lua` | `fetcher`: per-repo fan-out, the fetch-interval gate and `last_fetch.json`, the success/error summary, and which notifications a background cycle suppresses |
| `health_spec.lua` | `health`: every branch of the `:checkhealth` report, read back through a stubbed `vim.health` |
| `retention_spec.lua` | `retention`: compact/prune/`run_all`, plus the 24h `maybe_run_all` rate limit and `format_bytes` |
| `watch_filter_spec.lua` | `watch_exclude`/`watch_forks`, and that neither touches the explicit `repos` list |
| `repo_manifest_spec.lua` | `data/repos.json`: who counts as public (every doubt is a no), renames, broken and newer files |
| `renamed_repo_spec.lua` | a repository renamed a moment ago, nothing stored below the new name: every date is the real one |
| `popular_history_spec.lua` | first/last seen of referrers and paths, taking snapshots in before retention deletes them |
| `foreign_spec.lua` | cleaning referrers, paths and titles, in the commands and in the digest |
| `traffic_export_spec.lua` | `github-traffic/1`: public repositories only (every doubt is a no), and that it writes each example document |
| `traffic_contract_spec.lua` | every document in `schemas/github-traffic/1/examples` against the JSON Schema and the rules it cannot say (`json_schema.lua` is the checker) |
| `slice_spec.lua` | `slice`: background jobs in short steps (the time budget, turns for timers in between, one job after another, also after one raised, no effect outside a job) |
| `statusline_spec.lua` | `statusline`: directory→slug resolution via `git remote` (cached, including the negative "not a repo" answer), the views-this-week TTL cache (hit and cold-after-`invalidate()`), every "renders empty" branch, and the `lualine_component` alias |
| `storage_spec.lua` | `storage`: the read memo and its invalidation, the on-disk layout, the directory listing, deletion |
| `ui_state_spec.lua` | `state/ui_state`: setters against real buffers/windows, validity, teardown |
| `usrcmds_spec.lua` | every `bindings/usrcmds/*` subcommand's `execute()`/`complete()`, plus the composer verb (`:GithubStats` registration, subcommand completion, argument routing, the bang) |
| `visualization_spec.lua` | `visualization`: sparkline sampling/normalization/ramp choice, `calculate_stats`, both chart builders |
| `integration/dashboard_flow_spec.lua` | open → navigate → close as one flow |

## What is deliberately not covered

- **`lua/github_stats/@types/*.lua`, `dashboard/@types/init.lua`,
  `state/@types/init.lua`** — pure `---@meta` annotation files. No runtime
  code, nothing to assert.
- **`config/DEFAULTS.lua`** — a declarative table with no branching. Its
  values are asserted indirectly wherever a fallback is tested (dashboard
  state defaults, retention windows, the preset catalogue, keybindings).
- **`health.lua`'s real API probe against github.com** — the probe's own
  branching (200/401/403/404/other, undecodable body, empty body,
  curl-level failure) is covered through a stubbed `lib.nvim.net.curl`; what
  is not covered is an actual request, on purpose.
- **`dashboard/render.lua`'s window-level side effects** beyond what
  `dashboard_render_spec.lua` reads back from the buffer — cursor placement
  and the buffer contents are asserted; terminal-level drawing is not
  something a headless run can observe.
- **The `_pdf` export variants beyond the pdfport contract** — the lines
  handed to `pdfport.create()` are asserted, the PDF itself is not: producing
  one needs pandoc plus a TeX engine as real external processes.
- **`integrations/menu`'s rendering** — the item list and every callback are
  covered; opening the menu is `ui.contextmenu`'s path, tested
  there.

## Bugs this suite found, now fixed

Four defects came out of writing and re-auditing this suite; all are fixed,
and the assertions stayed on as regression guards:

- `bindings_spec.lua` — `usrcmds.utils.split_lines()` appended a trailing
  empty line to every result (its `([^\n]*)\n?` pattern matched once more at
  the end of the subject). `show_float()` runs it per element of a line array,
  so every multi-line report came out double-spaced. It now splits with
  `vim.split(..., { plain = true })`: a trailing newline still yields a
  trailing empty line, a string without one no longer does.
- `export_spec.lua` — `export.lua`'s `write_lines()` pcalled the `writefile`
  but not the `mkdir` that `ensure_parent_dir()` does first, so a parent
  directory that cannot be created escaped as a raw `E739`.
  `ensure_parent_dir()` now returns `(ok, err)` and the failure is reported as
  "Failed to create directory: ...", like any other export failure.
- `dashboard_lifecycle_spec.lua` — the `BufWipeout` handler ran the whole
  teardown chain, `ui_state.delete_buffer()` included, against the very buffer
  being wiped. A `pcall` contains the Lua error but not the Vim one, so
  `E937: Attempt to delete a buffer that is in use` still surfaced whenever
  the buffer was wiped while still displayed in its window — which is what
  `nvim_buf_delete()` from another plugin's cleanup does, unlike `:q`,
  `:bwipeout` or `:bdelete`, all of which were and are quiet. The handler now
  calls `ui_state.forget_buffer()` first, so the redundant delete is skipped.
- `fetcher.lua`'s `get_last_fetch_file()` and `retention.lua`'s
  `get_last_run_path()` both built their tracking-file path as
  `config.get_storage_root() .. "/../<name>.json"` — a literal `..` handed to
  `lib.nvim.fs.json`'s mkdir/write/rename calls to reach the directory one
  level above `data/`, instead of naming that directory directly via
  `config.get_config_dir()`. Resolving the traversal correctly depends on
  every layer between there and the syscall agreeing, which held on one
  machine and not on at least one CI runner, where the file the write had
  just produced came back unreadable to the very next call. Both now call
  `get_config_dir()` directly; no traversal is left to resolve inconsistently.

Related, and noted rather than pinned: the `M.complete()` functions in
`bindings/usrcmds/*.lua` have no caller left — `:GithubStats <sub>` completes
through composer's registered `GH_REPO`/`GH_DATE_OR_PRESET`/`GH_PERIOD` types
instead — and their slot arithmetic still counts from the pre-composer flat
`:GithubStatsShow ...` command line. `usrcmds_spec.lua` exercises them in that
legacy shape, since they remain reachable as public API.

## A bug this suite found, pinned rather than fixed

- `dashboard_render_spec.lua`'s `"BUG: a multibyte dashboard.time_range
  breaks the header's fixed display width"` — `dashboard/render.lua`'s
  `fit_width()` pads and truncates the header's status line by *byte*
  length (`#str`), not display width (`vim.fn.strdisplaywidth`). That is
  invisible for the fixed 7d/30d/90d/max cycle and for anything
  `analytics.parse_time_range` accepts through the interactive prompt (all
  ASCII by construction), but `dashboard.time_range` is not actually
  restricted to those: `dashboard/state.lua`'s `init_state()` takes
  whatever string a config sets with no format check at all, so a
  multi-byte value (a custom preset name, say) throws the byte-vs-column
  arithmetic off and the status line comes out a different display width
  than the rest of the header box, silently. Fixing `fit_width()` properly
  needs display-width-aware truncation and padding (tracking column width
  per character, including double-width ones) rather than a one-line
  change, so this is pinned against the current (buggy) behaviour instead
  of fixed in place — a real fix is a deliberate, visible change to make on
  its own.

## A test-suite-only bug fixed along the way

- `retention_spec.lua`'s own `today_midnight()` helper read UTC calendar
  fields with `os.date("!*t")`, then fed that table straight into
  `os.time(parts)` — and `os.time(table)` always interprets its argument as
  *local* time, so this silently re-added the local UTC offset on top of
  values that were already UTC. That is a no-op for most of the day,
  but for any local zone ahead of UTC it walks the
  result back across midnight for the first few hours of the UTC day,
  computing "today" as UTC-yesterday and shifting every fixture date in the
  file by one day. It surfaced as `compact_metric`'s cutoff test flipping
  between 11 and 12 deleted files depending on what time of day the suite
  happened to run — reproducible, not flaky, for whoever ran it inside that
  window. `today_midnight()` now uses `os.time()` directly (no argument),
  the same value `retention.lua`'s own `cutoff_date()` already builds on,
  with no local-time reinterpretation to introduce the offset in the first
  place.
